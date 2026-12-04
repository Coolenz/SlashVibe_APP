# Agent instructions for this plugin

This directory is a SlashVibe plugin: a Node.js process that the SlashVibe app
runs on the user's Mac. It shows a screen on the user's device and a page
inside the app. The `slashvibe` library in `node_modules/slashvibe` speaks to
the app and handles its timing rules. Your work is `plugin.js` and `page/`.

## Files

| File | What it is |
|---|---|
| `manifest.json` | Identity, entry, settings, page. The app reads it when it starts. |
| `main.js` | The entry: two lines. Leave it. |
| `plugin.js` | The plugin: `activate` and `deactivate`. |
| `page/index.html`, `page/app.js` | The page inside the app. |
| `node_modules/slashvibe/` | The library. Do not edit it. |

## Rules

Each rule ends in something the app really does.

| Rule | If you break it |
|---|---|
| Never block the event loop for more than a few seconds. CPU-heavy or synchronous work belongs in a worker thread or a child process. | The answer to the app's `ping` is late. The app kills the process and restarts it with a growing delay. |
| Never call `process.exit()`. Return from `deactivate` and let the library exit. | Cleanup is skipped and the last lines of output are lost. |
| `deactivate` finishes within 2 seconds: stop timers, end child processes. | `SIGTERM` after 2 s, `SIGKILL` after 5 s. |
| Send pixel frames only between `sv.device.onVisible` and `onHidden`. With `sv.device.render`, the library takes care of resending. | A frame with no display session is a protocol violation: the connection closes. |
| Keep a component tree within 200 nodes, 50 items per list and 500 characters per string. | The whole tree is rejected. |
| Treat `sv.device.onSelect(index)` as the truth for a list's `selected`, and use that index in the next tree. | A tree that sets `selected` to a new value moves the selection itself, over the user's joystick move. |
| Keep state only through `context.state` or under `context.dataPath`. | The plugin directory is replaced on upgrade. |
| Read secrets with `sv.config.get(key)`. Never log a config value, or put one on a command line or in a URL. | Secrets end up on the Output tab, in plain sight. |
| Keep the package self-contained. No install step, nothing that compiles on the user's machine. | The app runs no package manager. |
| Declare `engine.version` honestly. The library needs `22.4`. | A user whose Node is older sees **Can't start**. |
| Never change `id` in `manifest.json` after the plugin is released. | Settings, enablement and data are kept by `id`. A new `id` is a new plugin. |
| Ask only for what the user set up. A plugin that needs a token declares it as a `secret` setting and says so. | Nothing works on first run, and nothing explains why. |

## The API at a glance

```js
const sv = require('slashvibe');

module.exports = {
  activate(context) {
    sv.device.onVisible(() => { /* the screen is yours */ });
    sv.device.onHidden(() => { /* stop sending */ });
    sv.device.onKey((click) => { /* click.key: KEY1, KEY2, KEY3, UP, DOWN, LEFT, RIGHT */ });
    sv.device.onSelect((index) => { /* the joystick moved the list selection */ });
    sv.device.start(30);                                   // pixel frames at 30 fps
    sv.device.render({ type: 'text', text: 'Hello', style: 'title' });  // or a component tree
    sv.device.sendFrame(jpeg);                             // Uint8Array, one complete JPEG
    sv.mic.subscribe('deviceMic');  sv.mic.onFrame((pcm, format) => {});  // or 'systemMic'
    sv.page.onMessage((data) => {});
    sv.page.post({ type: 'state', count: 1 });
    sv.sidebar.setBadge('3');
    sv.config.get('key');  sv.config.onChange((change) => {});
    context.state.get('key');  context.state.set('key', 1);
    sv.log('started', 'info');
  },
  deactivate() {},
};
```

Components and their fields: the SDK's `display.md`. The page bridge: `page.md`.
The library: `node.md`.

## The loop

1. Edit.
2. From the SlashVibe repository, mirror the directory into the app:

   ```sh
   ./Scripts/dev/plugin_sdk.sh sync <this directory>
   ```

   Run `./Scripts/dev/plugin_sdk.sh vendor <this directory>` instead when the
   library changed.
3. Restart the app. A new folder is scanned only at start; after that, click
   **Restart Plugin** on the plugin's page.
4. Read the **Output** tab on the plugin's page, and the host log:

   ```sh
   /usr/bin/log stream --level debug \
     --predicate 'subsystem == "com.slashvibe.desktop" AND category == "devicePlugin"'
   ```

## Verify before you report

- [ ] `node --check plugin.js && node --check main.js && node --check page/app.js` passes.
- [ ] `manifest.json` is valid JSON and `id` is unique among installed plugins.
- [ ] With the SlashVibe repository and Xcode on this machine, the plugin runs
  under the app's real code:

  ```sh
  TEST_RUNNER_SLASHVIBE_PLUGIN_SMOKE=<this directory> \
    ./Scripts/testing/run_single_test.sh SlashVibeLogicTests/PluginSDKConformanceTests
  ```

  Then look for `pluginLink.session ready plugin=<id>` in the raw log. Without
  the `TEST_RUNNER_` prefix the variable does not reach the test, and the run
  passes without checking this plugin.
- [ ] In the app: the status is **Running**, the page shows data, and on a
  device the screen shows the plugin and the keys respond.

You cannot see the device or the Output tab. Ask the user to paste the Output
tab and to say what the screen shows.

Report what you verified and how, and what you could not verify.

## When it does not work

| What you see | Look at |
|---|---|
| **Running · connecting…**, then **Can’t start · not responding** | `activate` never returned (15 s timeout), or it crashed: the end of the Output tab |
| **Restarting in N s** | The end of the Output tab; `heartbeat timed out` in the host log means the event loop was blocked |
| **Can't start** | The plugin's page: the Node version it needs |
| Running, nothing on the screen | Another plugin holds the screen, or no device and no preview: open the plugin's page on **Manage plugins** |
| The connection keeps closing | `pluginLink.session rejected code=… detail=…` in the host log; `detail` names the rule |

The full list is in the SDK's `troubleshooting.md`.
