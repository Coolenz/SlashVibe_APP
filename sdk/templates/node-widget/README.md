# Counter: Node template for a SlashVibe plugin

A counter that lives on the device screen and in the app, driven by the device
keys, the joystick and the page. Start from this directory, rename things, and
delete what your plugin does not need.

It uses the official Node library, `slashvibe`, which speaks to the app for you:
handshake, heartbeat, reconnects, retries and the display keep-alive. Your code
is `activate` and `deactivate`.

## What it shows

| In `plugin.js` | Use |
|---|---|
| `sv.device.render(tree)` | Draw on the device with a component tree |
| `sv.device.onSelect` | Joystick up and down move the selected row of the first list |
| `sv.device.onKey` | KEY1 adds, KEY2 subtracts |
| `sv.config.get` and `sv.config.onChange` | Read the settings the user edits in the app |
| `sv.sidebar.setBadge` | Text next to the plugin in the app sidebar |
| `sv.page.post` and `sv.page.onMessage` | Talk to the page (`page/index.html`) |
| `context.state` | Keep the count across restarts |

In `page/index.html` and `page/app.js`: use the app's colors and fonts through
CSS variables, stay inside the app's insets, and exchange messages with the
process.

## Run it

1. Copy this directory out of the repository and give it an identity: set `id`
   and `displayName` in `manifest.json`. The `id` must differ from every other
   plugin you have installed.
2. Copy the library in:

   ```sh
   cd <this repository>
   ./Scripts/dev/plugin_sdk.sh vendor <your plugin directory>
   ```

3. Install it, either way:
   - **Import.** In the app: **Manage plugins › Import Plugin…**, then choose
     your directory. It starts at once.
   - **Mirror.** Run `./Scripts/dev/plugin_sdk.sh sync <your plugin directory>`,
     then restart the app.

4. Open the plugin's page, or the device: the counter is there.

The `$schema` line in `manifest.json` only resolves while the directory is
inside this repository. It is optional.

## Change it

| To | Edit |
|---|---|
| What the device shows | `render()` in `plugin.js`; components are listed in `sdk/docs/display.md` |
| What the page shows | `page/index.html`, `page/app.js` |
| Settings in the app | `config` in `manifest.json`; field types are listed in `sdk/docs/manifest.md` |
| What the keys do | `sv.device.onKey` in `plugin.js` |

After a change, import or `sync` again and click **Restart Plugin** on the
plugin's page. A changed `manifest.json` needs an app restart.

Read `AGENTS.md` before you hand this directory to a coding agent; it holds the
rules that keep a plugin connected.
