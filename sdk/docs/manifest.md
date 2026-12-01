# The manifest and the package

A plugin is a directory with a `manifest.json` in it. The manifest is the only
file the app reads by itself: it says what the plugin is called, how to start
it, which settings it has and whether it ships a page.

- **Authority.** The package format is specified in
  `docs/modules/Plugins/plugin-package-v1.md` and the process
  contract in `plugin-process-lifecycle.md` in the same directory (both
  written for the host team). If they disagree with this page, they win and this
  page has a bug. The reader the app uses is
  `Sources/SlashVibeInfrastructure/DevicePlugins/DevicePluginManifestReader.swift`.
- **Machine-readable form.** `sdk/schemas/manifest.schema.json`. Point the
  `$schema` key at it to get validation in your editor.
- **Related pages.** [process.md](process.md) for what the app does with the
  package, [page.md](page.md) for the page it can contain.

## 1. The package

| Rule | Detail |
|---|---|
| One directory | Everything the plugin needs is inside one directory. |
| Entry | The file `entry` names, relative to the directory. |
| Dependencies | Carried inside the directory. The app never runs a package manager or an installer. |
| Zip | A `.zip` must unpack to exactly one root folder that holds the manifest. |
| Install | The app copies the directory into `~/.slashvibe/plugins/`. Your plugin cannot rely on its original location. |

The app reads the manifest once, when it starts or when the package is
imported. A changed manifest takes effect after an app restart; changed code
takes effect after **Restart Plugin**.

## 2. `manifest.json`

| Field | Type | Required | Description |
|---|---|---|---|
| `id` | string | yes | Stable identity: letters, digits, `.`, `_`, `-`, at most 64 characters. |
| `displayName` | string | yes | Shown in the app: the sidebar, the page header, **Manage plugins**. |
| `entry` | string | yes | Path of the file to start, relative to the plugin directory. |
| `version` | string | yes | Your version, shown in the app. |
| `author` | string | no | Non-empty when present. |
| `description` | string | no | One or two sentences, shown in the app. Non-empty when present. |
| `kind` | string | no | What the app may do with the plugin: `device` or `speech-recognition`. Section 2.3. |
| `engine` | object | no | Runtime the entry needs. Without it, `entry` must be an executable file. Section 4. |
| `page` | object | no | A web page the app shows. Section 5. |
| `config` | array | no | Settings the user can edit in the app. Section 6. |

A path in the manifest (`entry`, `page.entry`, `page.icon`) stays inside the
plugin directory: no leading `/` or `~`, and no `..` segment.

```json plugin-manifest
{
  "id": "com.example.notes",
  "displayName": "Notes",
  "entry": "main.js",
  "version": "1.2.0",
  "author": "Example Inc.",
  "description": "Quick notes on the device and in the app.",
  "engine": { "type": "node", "version": "22.4" },
  "page": { "title": "Notes", "entry": "page/index.html", "icon": "assets/icon.svg" },
  "config": [
    { "key": "notes.limit", "title": "Notes to show", "type": "number", "defaultValue": 5 },
    { "key": "notes.sort", "title": "Sort by", "type": "choice", "options": ["newest", "oldest"], "defaultValue": "newest" },
    { "key": "notes.pinned", "title": "Show pinned first", "type": "boolean", "defaultValue": true },
    { "key": "notes.token", "title": "Sync token", "type": "secret", "defaultValue": "" }
  ]
}
```

The smallest manifest, for a plugin that is a compiled program:

```json plugin-manifest
{
  "id": "com.example.clock",
  "displayName": "Clock",
  "entry": "clock",
  "version": "0.1.0"
}
```

### 2.1 `id`

The `id` is the plugin's identity for everything the app keeps:

- its settings file and its data directory,
- whether the user enabled it,
- which running process and which connection belong to it,
- which installed plugin an import replaces: importing a package whose `id` is
  already installed upgrades that plugin.

**Never change the `id` after you release.** A new `id` is a new plugin: it
starts with default settings and an empty data directory, and it appears next to
the old one. Use a domain you control, as a reverse domain name.

### 2.2 What the app rejects

A manifest that fails any rule below is not loaded; the plugin shows as failed
on **Manage plugins**.

```json plugin-manifest-invalid
{ "id": "com.example.notes", "entry": "main.js", "version": "1.2.0" }
```

`displayName` is required.

```json plugin-manifest-invalid
{ "id": "com.example/notes", "displayName": "Notes", "entry": "main.js", "version": "1.2.0" }
```

Only letters, digits, `.`, `_` and `-` are allowed in `id`.

```json plugin-manifest-invalid
{ "id": "com.example.notes", "displayName": "Notes", "entry": "../shared/main.js", "version": "1.2.0" }
```

The entry cannot leave the plugin directory.

```json plugin-manifest-invalid
{ "id": "com.example.notes", "displayName": "Notes", "entry": "main.js", "version": "1.2.0", "engine": { "type": "deno" } }
```

`node` and `python` are the only engine types. A runtime the app cannot start
for you is started by a script instead: see section 4.

```json plugin-manifest-invalid
{ "id": "com.example.notes", "displayName": "Notes", "entry": "main.js", "version": "1.2.0", "config": [
  { "key": "notes.sort", "title": "Sort by", "type": "choice", "defaultValue": "newest" }
] }
```

A `choice` field needs `options`.

Two more rules are checked by the app, not by the schema: config keys must be
unique, and the `defaultValue` of a `choice` must be one of its `options`.

### 2.3 `kind`

`kind` says what the app may do with your plugin. The manifest declares only
the kind; it cannot change any of it by itself. Three things are fixed per
kind: how the process runs, whether the plugin can take over the device screen,
and whether it may declare `page`.

| `kind` | Process | Device screen | `page` |
|---|---|---|---|
| `device`, also when `kind` is absent | Long-running: the app starts it and keeps it running | Can take it over | May |
| `speech-recognition` | One-shot: the app starts it once per dictation | No | Cannot |

Everything else in this page is about a `device` plugin. A `speech-recognition`
plugin is a different kind of program: an adapter that receives audio on
standard input and returns text on standard output, with no PluginLink
connection. How to write one is in [speech-recognition.md](speech-recognition.md).

A `speech-recognition` plugin is imported, enabled and configured like any
other plugin, and is then listed under **Settings › Voice › Recognition
service**.

```json plugin-manifest
{ "id": "com.example.my-asr", "kind": "speech-recognition", "displayName": "My recognition service", "entry": "adapter.py", "version": "1.0.0", "engine": { "type": "python", "version": "3.9" } }
```

An unknown `kind` is rejected: the app never guesses what to do with a plugin.

```json plugin-manifest-invalid
{ "id": "com.example.notes", "displayName": "Notes", "entry": "main.js", "version": "1.2.0", "kind": "widget" }
```

A `speech-recognition` plugin has no process for a page to talk to, so it
cannot declare `page`.

```json plugin-manifest-invalid
{ "id": "com.example.my-asr", "kind": "speech-recognition", "displayName": "My recognition service", "entry": "adapter.py", "version": "1.0.0", "page": { "title": "Status", "entry": "status.html" } }
```

## 3. Versions

`version` is free text for your users. `engine.version` is a minimum the app
checks: dotted numbers without a leading zero, such as `"22"`, `"22.4"` or
`"3.12"`.

## 4. `engine`: the runtime

The app does not install or manage runtimes. **You bring your own runtime**,
and so does everyone who installs your plugin.

| Field | Type | Required | Description |
|---|---|---|---|
| `type` | `"node"` or `"python"` | yes | Which runtime to look for |
| `version` | string | no | Minimum version, section 3 |

| `type` | Commands tried | Started as |
|---|---|---|
| `node` | `node` | `node <entry>` |
| `python` | `python3`, then `python` | `python3 <entry>` (or `python <entry>`) |

With an `engine`, the app runs the runtime itself and reads `entry` as a script:
`entry` needs to exist, but does not need the executable bit.

How the runtime is found, and what follows from it:

- The app looks along the `PATH` of your login shell, then in
  `/opt/homebrew/bin` and `/usr/local/bin`. A runtime installed with Homebrew or
  a version manager is found; one that is only on the `PATH` inside an editor is
  not.
- The runtime must be on the machine **before the app starts it**. When it is
  missing or too old, the plugin shows **Can’t start** with the requirement on
  **Manage plugins**, writes a `[SlashVibe] engine not ready` note to its
  **Output** tab, and posts a notice with a copyable install command.
- The plugin process gets that `PATH` too, so tools your code calls with a bare
  name are found the same way.
- The login shell `PATH` is harvested once per app run; when `engine.version` is
  set, `<engine> --version` is run at launch (with a 3 s timeout) to check the
  minimum. A runtime that hangs on `--version` counts as missing.

Four constraints follow from "you bring your own runtime". They are what keeps
a plugin installable by copying a directory:

1. **Carry your dependencies.** The app runs no `npm install`, no `pip install`.
   Put them inside the plugin directory.
2. **No native extensions that need a build.** Anything that has to be compiled
   on the user's machine is not installed by the app.
3. **State goes to the data directory**, never next to the code. An upgrade
   replaces the plugin directory. See [process.md](process.md#32-data-directory).
4. **Read secrets from the config file**, never from the environment or the
   command line. The app puts none there. See [process.md](process.md#31-config-file).

**A runtime that is not `node` or `python`**: compile to an executable and
leave `engine` out, as the `swift-pixel` template does. A small launcher script
works too, but a shell script alone cannot speak the protocol: the heartbeat and
the reconnect loop need a real event loop.

## 5. `page`: a web page in the app

| Field | Type | Required | Description |
|---|---|---|---|
| `title` | string | yes | The page header, at most 64 characters |
| `entry` | string | yes | The HTML file, relative to the plugin directory |
| `icon` | string | no | An image for the plugin in the app, relative to the plugin directory |

With a `page`, the app lists the plugin in its sidebar and shows a header above
your page. The page is a normal web page that talks to your plugin process
through a small bridge. Everything about it is in [page.md](page.md).

A plugin that declares a `page` is also told when the app's language changes
(`languageChanged`).

## 6. `config`: settings

Each entry becomes one field of a form on the plugin's page in the app.

| Field | Type | Required | Description |
|---|---|---|---|
| `key` | string | yes | How your code reads the value. Letters, digits, `.`, `_`, `-`, at most 64 characters. |
| `title` | string | yes | The label in the form |
| `type` | string | yes | `string`, `secret`, `number`, `boolean` or `choice` |
| `defaultValue` | string, number or boolean | no | The value before the user changes anything |
| `options` | array of string | for `choice` | The choices, in the order shown |

| `type` | Form control | `defaultValue` | Value in the config file |
|---|---|---|---|
| `string` | text field | string | string |
| `secret` | text field with the text masked; a button reveals it | string | string |
| `number` | text field that takes a number; an entry that is not a number is not written | number | number |
| `boolean` | switch | boolean | boolean |
| `choice` | pop-up menu | string, one of `options`; the first option when absent | string |

- **No save button.** Switches and menus are written as soon as they change.
  Text fields autosave shortly after typing stops (and immediately on Enter,
  focus loss, or leaving the page).
- **Prefix your keys.** Keys are flat strings. A prefix such as `notes.` keeps
  them apart when you copy code between plugins.
- Titles are shown as you write them; the app does not translate them. Pick the
  language of your users, or keep both short.
- The first `choice` option is the default when `defaultValue` is absent.
- The form only edits what `config` declares. Nothing else of your plugin is
  configurable in the app.

How the values reach your code is in [process.md](process.md#31-config-file):
a JSON file whose path is in `SLASHVIBE_PLUGIN_CONFIG`.
