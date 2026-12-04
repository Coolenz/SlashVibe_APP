# Troubleshooting

Two places hold the evidence. Read both before you change code.

1. **The plugin's Output tab.** Everything your process wrote to stdout and
   stderr since the app started. It survives plugin restarts and is gone when
   the app quits.
2. **The host log.** What the app did with your process and your connection:

   ```sh
   /usr/bin/log stream --level debug \
     --predicate 'subsystem == "com.slashvibe.desktop" AND category == "devicePlugin"'
   ```

   Add `AND eventMessage CONTAINS "<your plugin id>"` to see only your plugin.
   Use `log show --last 10m` with the same predicate for the past.

The lines to look for are listed in [process.md](process.md#6-host-log). The
most useful one is `pluginLink.session rejected code=… detail=…`: `detail`
names the rule that was broken.

## 1. Status on Manage plugins

| Label | Meaning | Go to |
|---|---|---|
| **Disabled** | The user turned it off | Section 2 |
| **Starting…** | Being launched | Wait |
| **Running · connecting…** | The process is alive, but not ready | Section 3 |
| **Running** | Connected and ready | Sections 5 and 6 |
| **Restarting in N s** | The process died on its own | Section 4 |
| **Can’t start** | The app could not launch it | Section 2 |

## 2. It does not start

| What you see | Cause | Fix |
|---|---|---|
| **Can’t start**, and **Manage plugins** names a runtime, as `Node.js ≥22.4` (and a floating notice offers **Copy install command**, e.g. `brew install node`) | The runtime is missing, or older than `engine.version` | Install or upgrade it, then click **Restart Plugin**. The app looks along the `PATH` of your login shell and in the Homebrew directories. |
| **Can’t start**, and the Overview banner / **Output** tab says it could not start | The entry file is missing or not executable, or the process could not be spawned | Check the Overview banner, **Output** tab (`[SlashVibe]` note), and host log (`plugin.launch failed id=… error=…`). A plugin without an `engine` needs the executable bit on its entry file: `chmod +x <entry>`. |
| **Can’t start · quit 5 times in a row** | The process crashed 5 consecutive times without becoming ready | Check the **Output** tab and host log for the crash, fix it, then click **Restart Plugin**. |
| **Can’t start · not responding** | The process did not send `ready` within 15 seconds of launch | See section 3 below, fix `activate` / readiness, then click **Restart Plugin**. |
| The plugin is not in the list | Its folder was added while the app was running, or its manifest was rejected | Restart the app. Rejected folders are listed on **Manage plugins**. Check the manifest against [manifest.md](manifest.md#22-what-the-app-rejects). |
| It is in the list and **Disabled** | The user disabled it | Turn on its **Enabled** switch. |

## 3. `Running · connecting…`, then `Can’t start · not responding`

The app is waiting for `ready`, and your process has not sent it. After 15
seconds without `ready`, the app stops the process and marks it **Can’t start ·
not responding**.

| Cause | Fix |
|---|---|
| `activate` never returns | Return once initialized. Do slow work after `activate`, not inside it. |
| `activate` crashed | The error is on the Output tab. In Node the library exits with status 1. |
| Your code is waiting for something in `activate`: the network, a file, a child process | Time out, or move it after `ready`. |
| Hand-written client: `ready` is never sent, or sent on a connection that was replaced | Follow [implementing.md](implementing.md#33-become-ready). |
| The token was rejected | The host log shows `rejected code=unauthorized`. It happens when a process outlives the app run that launched it. Restart the plugin. |

## 4. `Restarting in N s`

The process exited on its own and the app relaunches it with a growing delay.
Find out why it exited:

| Evidence | Cause | Fix |
|---|---|---|
| The end of the Output tab holds an exception | A crash | Fix the exception |
| The host log shows `pluginLink.session heartbeat timed out` | No answer to `ping` within 5 s: the event loop was blocked | Move long or synchronous work off the thread that answers `ping` |
| `[slashvibe] 3 protocol violations in a row; exiting instead of reconnecting again` on stderr | The library gave up reconnecting: every connection broke the same rule | Section 7 |
| The process ended cleanly right after it started | It called `exit` itself | In Node, never call `process.exit()`. In Swift, return from `deactivate`. |

`plugin.exited id=… status=… restartAttempt=…` in the host log gives the exit
status. The app does not read it; it is there for you.

## 5. Nothing on the device

| What you see | Cause | Fix |
|---|---|---|
| Status **Running**, no picture, no error | Your plugin holds no display session. Another plugin has the screen or the user selected another display source (`busy`, or your session ended with `switched`), or there is no device and no preview. | With the libraries: they keep asking — press `KEY4` on the device until your plugin is the selected source. Open the plugin's page on **Manage plugins** to get a preview. Hand-written: retry `displayStart` with backoff. |
| The device shows its own waiting screen | No frame arrived for 2 seconds | Send a frame at least every 2 seconds, for a still picture too. With a component tree, the library resends it. With pixel frames, you send. |
| The picture is upside down | The frame is not rotated the way the device expects | The frame is the logical picture rotated 90° counter-clockwise. See [display.md](display.md#2-the-screen). |
| `displayFrameRejected`, reason `sizeMismatch` | The frame is not `width × height` from `displayStarted` | Take sizes from `device.parameters`, not from constants |
| `displayFrameRejected`, reason `progressive` or `malformed` | Not a baseline JPEG, not three components, or bytes before or after the image | See [display.md](display.md#41-what-the-app-accepts) |
| `displayFrameRejected`, reason `tooLarge` | Larger than `maxFrameBytes` | Lower the JPEG quality |
| `displayFrameRejected`, reason `invalidView` | The component tree broke a limit, has an unknown component, or an image path that leaves the plugin directory | See [display.md](display.md#31-rules) |
| The keys and the joystick do nothing | A preview surface has no input, or another source currently holds the device screen | Test on the device (or simulated device) and press `KEY4` until your plugin is selected |
| Speaker audio is silent | Previews drop audio. The device drops it while it shows its own menu. Audio sent faster than real time is dropped. | Test on the device; send 20 ms of audio every 20 ms |
| The selected row of a list jumps back | Hand-written client: the tree you resend still carries the old `selected` | Remember the row the joystick moved to and resend the tree with it. The libraries do this for you. |
| The picture stopped after a while | The session was taken away: the device disconnected, or the app moved you between the device and a preview | `onStopped` tells you why. The library asks again when it can. |

## 6. The page

| What you see | Cause | Fix |
|---|---|---|
| *Plugin isn’t running*, with a **Start** button | The plugin process is not running | Start it. The page loads when the plugin is ready. |
| The page stays on its own "waiting" text | The plugin never answered | The page posts `page.ready` when it loads; the plugin must answer with the state. See [page.md](page.md#4-startup-the-page-asks-for-its-state). |
| *This plugin page couldn’t load.*, with **Retry** | `page.entry` does not point to the HTML file | Fix the path in the manifest, then restart the app |
| Unstyled, or the wrong colors | The page hard-codes colors or draws its own background | Use the injected variables. See [page.md](page.md#6-colors-fonts-and-language). |
| The content is hidden under the header | The page ignores the insets | Lay the content out with `--sv-inset-top` and `--sv-inset-x` |
| A link does nothing | Only `http` and `https` links that the user clicks open; they open in the default browser | Keep navigation inside the page, or open links with `<a href>` and a full URL |
| A frame of the page cannot send to the plugin | Only the top-level page can post | Post from the top-level page |

## 7. `invalidMessage`: the app closed the connection

The host log shows `pluginLink.session rejected code=invalidMessage detail=…`,
then your process reconnects. If every connection breaks the same rule, the
libraries exit after three times, and the app restarts the plugin with growing
delays.

| `detail` | What went wrong |
|---|---|
| `first frame must be hello` | Something was sent before `hello` on a new connection |
| `expected a JSON text frame` | A binary frame arrived before the handshake |
| `business message before ready` | A business message arrived before `ready` |
| `unexpected message after hello` | `hello` was sent twice, or a message that only the app may send |
| A decoding error that names a key or a type | An unknown `op`, or a missing or mistyped field. Validate against `sdk/schemas/protocol.schema.json`. |
| `unknown binary op <n>` | The first byte of a binary frame was not `0x01` or `0x03` |
| `empty binary frame` | An empty binary frame was sent |
| `fps must be one of 15/30/45/60` | `displayStart` asked for another frame rate |
| `display frame without an active display session` | A pixel frame was sent with no session |
| `displayView without an active display session` | A component tree was sent with no session |
| `displayStop without an active display session` | `displayStop` was sent with no session |

The last four are judged by the part of the app that manages the screen, a
moment after the message passed the connection. All of them end the same way:
`error` with `invalidMessage`, then the connection closes.

If you use a library, none of these should happen. If one does, it is a bug in
the library: report it with the `detail` line and what your plugin did.

## 8. Settings

| What you see | Cause | Fix |
|---|---|---|
| The user changed a setting, nothing happened | Your code read the config once, at startup | React in `config.onChange`. The app never restarts a plugin for a setting. |
| A setting is missing from the form | It is not declared in `manifest.json`, or the manifest changed after the app started | Declare it, then restart the app |
| **This plugin has no settings.** | `config` is absent or empty | Declare fields in `manifest.json` |

## 9. Still stuck

Collect these and you have everything there is to see:

- the status label on **Manage plugins**;
- the last lines of the **Output** tab;
- the host log lines for your plugin id, from the start of the plugin;
- what you expected instead.
