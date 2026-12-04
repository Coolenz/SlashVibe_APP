# Quick start

From an empty directory to a plugin that runs in the app, in ten minutes.

## 1. Pick a starting point

| You want to | Start from | You need |
|---|---|---|
| Show text, lists, numbers on the device, and a page in the app | the `node-widget` template (JavaScript) | Node.js 22.4 or later |
| Draw every pixel yourself | the `swift-pixel` template (Swift) | Xcode, or `xcode-select --install` |
| Another language, or full control of the protocol | [implementing.md](implementing.md) | Nothing |

The templates are complete plugins: copy one, rename it, and delete what you
do not need.

## 2. Copy it out and name it

```sh
cp -R sdk/templates/node-widget ~/src/my-plugin
```

Open `my-plugin/manifest.json` and set two fields:

- `"id"`: a name no other installed plugin uses, as a reverse domain name,
  for example `com.yourname.myplugin`. Never change it after you release.
- `"displayName"`: what the user sees.

## 3. Copy the library in

The template carries no copy of the library. Put it there from the repository:

```sh
cd <this repository>

# JavaScript plugin
./Scripts/dev/plugin_sdk.sh vendor ~/src/my-plugin

# Swift plugin: then build it
./Scripts/dev/plugin_sdk.sh vendor-swift ~/src/my-plugin
~/src/my-plugin/build.sh
```

Run the `vendor` command again whenever the library changes.

## 4. Install it

Either way:

- **Import.** In the app: **Manage plugins › Import Plugin**, then choose
  `my-plugin`. It is installed and started at once. Import again after every
  change.
- **Mirror.** Run `./Scripts/dev/plugin_sdk.sh sync ~/src/my-plugin`, then
  restart the app. The app scans plugins when it starts, so a folder it has not
  seen before appears only after a restart.

## 5. Look at it

- **In the app.** If your plugin declares a `page` (like `node-widget`), it
  appears in the sidebar. Otherwise open it from **Manage plugins**.
- **On the device.** Turn the device 90° clockwise to see a plugin's picture
  upright.
- **Without a device.** On **Manage plugins**, select your plugin: its detail
  page shows what it sends to the screen. If you develop plugins often, switch
  on Developer Mode and open the **simulated device**.

## 6. The loop

1. Edit.
2. For Swift, run `build.sh`. For JavaScript, nothing to build.
3. Import the folder again, or run `sync`.
4. On the plugin's page in the app, click **Restart Plugin**.

Two places tell you what happened:

- The plugin's **Output** tab: everything your code printed.
- The host log, in a terminal:

  ```sh
  /usr/bin/log stream --level debug \
    --predicate 'subsystem == "com.slashvibe.desktop" AND category == "devicePlugin"'
  ```

A changed `manifest.json` is read only when the app starts.

When something does not work, go to [troubleshooting.md](troubleshooting.md).

## 7. Share it

Zip the directory so that the archive holds exactly one folder:

```sh
cd ~/src
ditto -c -k --keepParent my-plugin my-plugin.zip
```

Users install it with **Manage plugins › Import Plugin**. Remember that the
app installs nothing for them: everything the plugin needs must be inside the
folder.

## Next

- [node.md](node.md) or [swift.md](swift.md): the library you are using.
- [display.md](display.md): what you can show on the device.
- [page.md](page.md): the page inside the app.
- [manifest.md](manifest.md): settings and the rest of the manifest.
- [protocol.md](protocol.md): what goes on the wire, when you want to know.
