# Agent instructions for this plugin

This directory is a SlashVibe plugin: a Swift program that the SlashVibe app
runs on the user's Mac. It asks for the device screen, draws each frame and
sends it as JPEG. `PluginLinkClient.swift` is the library that speaks to the
app and handles its timing rules. Your work is `main.swift`.

## Files

| File | What it is |
|---|---|
| `manifest.json` | Identity, entry, settings. The app reads it when it starts. |
| `main.swift` | The plugin: the drawing, and `PixelsPlugin` with `activate` and `deactivate`. |
| `PluginLinkClient.swift` | The library. Do not edit it. |
| `build.sh` | Compiles both into `pixels`, the file that `entry` names. |
| `pixels` | The built program. Rebuild it before you install. |

## Rules

Each rule ends in something the app really does.

| Rule | If you break it |
|---|---|
| Never block the main thread for more than a few seconds: no `Thread.sleep`, no busy loop, no synchronous network call. Heavy work goes to `DispatchQueue.global()`, and you return with `DispatchQueue.main.async`. | The answer to the app's `ping` is late. The app kills the process and restarts it with a growing delay. |
| Use the library on the main thread only. Register handlers in `activate`. | The library asserts the thread and stops the process. |
| Send frames only between `SlashVibe.Device.onVisible` and `onHidden`. Stop the frame timer in `onHidden` and in `deactivate`. | A frame with no display session is a protocol violation: the connection closes. |
| Take the frame size and the byte limit from `SlashVibe.Device.parameters`. Never hard-code them. | A frame of the wrong size is rejected. |
| Encode baseline JPEG: 8-bit, three components, from the `FFD8` marker to the `FFD9` marker. `CGImageDestination` on a bitmap without alpha does this. | A progressive or grayscale JPEG is rejected. |
| The frame is the logical picture rotated 90° counter-clockwise. Draw in landscape coordinates through the transform in `renderFrame`. | The picture arrives upside down. |
| Keep the frame rate you asked for with `SlashVibe.Device.start(fps:)`: 15, 30, 45 or 60. Send at least one frame every 2 seconds, for a still picture too. | Faster frames are dropped. A silent device shows its waiting screen. |
| `deactivate` finishes within 2 seconds. | `SIGTERM` after 2 s, `SIGKILL` after 5 s. |
| Keep state only through `context.state` or under `context.dataPath`. | The plugin directory is replaced on upgrade. |
| Read secrets with `SlashVibe.Config.get`. Never log a config value. | Secrets end up on the Output tab, in plain sight. |
| Build with `./build.sh` before you install. The program must exist at `entry`. | The app reports **Can't start**: the entry is missing. |
| Never change `id` in `manifest.json` after the plugin is released. | Settings, enablement and data are kept by `id`. A new `id` is a new plugin. |

## The API at a glance

```swift
final class MyPlugin: SlashVibeExtension {
    func activate(_ context: SlashVibeContext) {
        SlashVibe.Device.onVisible { /* start the frame timer */ }
        SlashVibe.Device.onHidden { /* stop it */ }
        SlashVibe.Device.onKey { key in /* .key1, .key2, .key3, .up, .down, .left, .right */ }
        SlashVibe.Device.start(fps: 30)                 // or: SlashVibe.Device.render(tree)
        SlashVibe.Device.sendFrame(jpeg: data)          // or: SlashVibe.Device.sendSpeaker(pcm: data)
        SlashVibe.Mic.subscribe(.deviceMic)            // or .systemMic
        SlashVibe.Mic.onFrame { pcm, format in }
        SlashVibe.Page.post(["type": "state", "count": 1])
        SlashVibe.Page.onMessage { data in }
        SlashVibe.Sidebar.setBadge("3")
        let speed = SlashVibe.Config.get("pixels.speed")?.doubleValue
        context.state.set("count", 1)
        SlashVibe.log("started")
    }

    func deactivate() {}
}
```

Components for a tree instead of frames, the page bridge, and the library:
the SDK's `display.md`, `page.md` and `swift.md`.

## The loop

1. Edit, then build:

   ```sh
   ./build.sh
   ```

2. Install. In the app: **Manage plugins › Import Plugin**, and choose this
   directory. Or, from the SlashVibe repository, mirror it and restart the app:

   ```sh
   ./Scripts/dev/plugin_sdk.sh sync <this directory>
   ```

3. Click **Restart Plugin** on the plugin's page. A changed `manifest.json`
   needs an app restart.
4. Read the **Output** tab on the plugin's page, and the host log:

   ```sh
   /usr/bin/log stream --level debug \
     --predicate 'subsystem == "com.slashvibe.desktop" AND category == "devicePlugin"'
   ```

## Verify before you report

- [ ] `./build.sh` succeeds without warnings.
- [ ] `manifest.json` is valid JSON and `id` is unique among installed plugins.
- [ ] With the SlashVibe repository and Xcode on this machine, the plugin runs
  under the app's real code, and its frames pass the app's frame validation:

  ```sh
  TEST_RUNNER_SLASHVIBE_PLUGIN_SMOKE=<this directory> \
    ./Scripts/testing/run_single_test.sh SlashVibeLogicTests/PluginSDKConformanceTests
  ```

  Then look for `pluginLink.session ready plugin=<id>` in the raw log. Without
  the `TEST_RUNNER_` prefix the variable does not reach the test, and the run
  passes without checking this plugin.
- [ ] In the app: the status is **Running**, and on a device the screen shows
  the picture upright, with the device turned 90° clockwise.

You cannot see the device or the Output tab. Ask the user to paste the Output
tab and to say what the screen shows.

Report what you verified and how, and what you could not verify.

## When it does not work

| What you see | Look at |
|---|---|
| **Can't start** | Is `pixels` there? Run `./build.sh`. The host log has `plugin.launch failed`. |
| **Running · connecting…**, then **Can’t start · not responding** | `activate` never returned (15 s timeout), or it crashed: the end of the Output tab |
| **Restarting in N s** | The end of the Output tab; `heartbeat timed out` in the host log means the main thread was blocked |
| Running, nothing on the screen | Another plugin holds the screen, or no device and no preview: open the plugin's page on **Manage plugins** |
| `display frame rejected` in the host log | The reason at the end of the line: `sizeMismatch`, `malformed`, `progressive`, `tooLarge` |

The full list is in the SDK's `troubleshooting.md`.
