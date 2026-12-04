# Pixels: Swift template for a SlashVibe plugin

A plugin that draws its own frames: it asks for the device screen, renders a
moving pattern with CoreGraphics and sends it as JPEG frames. Start from this
directory when the component tree cannot express what you want to show.

It uses the official Swift client, `PluginLinkClient.swift`, which speaks to
the app for you: handshake, heartbeat, reconnects, retries and the session
rules. Your plugin is `activate` and `deactivate`.

## Requirements

- To **build**: the Swift toolchain. Install Xcode, or run
  `xcode-select --install`.
- To **run**: nothing beyond macOS. The built program is self-contained.

## Build and run

1. Copy this directory out of the repository and give it an identity: set `id`
   and `displayName` in `manifest.json`. The `id` must differ from every other
   plugin you have installed.
2. Copy the library in:

   ```sh
   cd <this repository>
   ./Scripts/dev/plugin_sdk.sh vendor-swift <your plugin directory>
   ```

3. Build:

   ```sh
   cd <your plugin directory>
   ./build.sh
   ```

   This compiles `PluginLinkClient.swift` and `main.swift` into `pixels`, the
   file that `entry` in `manifest.json` names.
4. Install it, either way:
   - **Import.** In the app: **Manage plugins › Import Plugin**, then choose
     your directory. It starts at once.
   - **Mirror.** From the repository, run
     `./Scripts/dev/plugin_sdk.sh sync <your plugin directory>`, then restart the app.

5. Look at the device, or open the plugin's page for a preview: the pattern is
   moving.

## What it shows

| In `main.swift` | Use |
|---|---|
| `SlashVibe.Device.start(fps:)` | Ask for the screen to send your own frames |
| `SlashVibe.Device.onVisible` / `onHidden` | Send frames only while the session lasts |
| `SlashVibe.Device.sendFrame(jpeg:)` | Send one complete baseline JPEG |
| `SlashVibe.Device.onKey` | KEY1 pauses, KEY2 and KEY3 change the speed |
| `SlashVibe.Config.get` and `SlashVibe.Config.onChange` | Read the settings the user edits in the app |
| `renderFrame` | Draw in landscape logical coordinates and emit a portrait frame |

## Change it

| To | Edit |
|---|---|
| What is drawn | `draw(_:in:)`, or replace `renderFrame` |
| What the keys do | `keyTapped` |
| Settings in the app | `config` in `manifest.json`; field types are listed in `sdk/docs/manifest.md` |
| Frame rate | The argument of `SlashVibe.Device.start(fps:)`: 15, 30, 45 or 60 |

After a change, build, import or `sync` again, then click **Restart Plugin** on
the plugin's page. A changed `manifest.json` needs an app restart.

`PluginLinkClient.swift` is copied into your plugin directory by `vendor-swift`. Do not edit it;
to update it, run `Scripts/dev/plugin_sdk.sh vendor-swift <your plugin directory>`.

Read `AGENTS.md` before you hand this directory to a coding agent; it holds the
rules that keep a plugin connected.
