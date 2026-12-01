# Agent instructions: SlashVibe plugins and the SDK

You are writing, fixing or changing a SlashVibe plugin, or the SDK itself.
Read the part that matches the task. Every rule below ends in a consequence
that is real: a process that gets killed, a connection that gets closed, a
plugin that cannot be installed.

If you are working inside one of the templates, its own `AGENTS.md` has what
you need and this file is optional.

## Part 1. Choose the path

| The task | Take | Read first |
|---|---|---|
| A speech recognition adapter: voice input through your own recognition service | No library. A program that reads and writes JSON Lines on standard input and output. Part 2 does not apply: there is no PluginLink connection | `docs/speech-recognition.md`, then the `kind` section of `docs/manifest.md` |
| A plugin in JavaScript or TypeScript | The `node-widget` template and the Node library | `docs/quick-start.md`, then `docs/node.md` |
| A plugin in Swift | The `swift-pixel` template and the Swift library | `docs/quick-start.md`, then `docs/swift.md` |
| A plugin in another language | Implement the protocol: Part 2 below | `docs/protocol.md`, then `docs/implementing.md` |
| Something the libraries do not expose | Stay on the library and use its raw link (`sv.link`, `SlashVibe.Link`); drop to Part 2 only if that is not enough | `docs/protocol.md` |
| A change to the SDK, the protocol reference or the templates | Part 3 below | This file |

Rules of thumb:

- Check the kind first. A speech recognition adapter is not a `device` plugin:
  it has no screen, no PluginLink connection and no page. A manifest that
  mixes the two is rejected at import.
- Prefer a library. A hand-written client is the right choice for a language
  the libraries do not cover, not for a plugin that could use one.
- Do not write a mock of the app to develop against. The app is the only
  arbiter of the protocol, and the tests in this repository already run
  plugins against its real code.
- Take field names, closed sets and limits from `docs/protocol.md` and
  `docs/display.md`, never from memory.
- Validate what you send: `schemas/protocol.schema.json`,
  `schemas/view.schema.json`, `schemas/manifest.schema.json` reject unknown
  and misspelled fields, which the app itself ignores.

## Part 2. Implementing the protocol yourself

This part is self-contained. Copy it into another repository if that is where
the client is written. `docs/protocol.md` expands each rule.

1. **Read the access point from the environment.** `SLASHVIBE_PLUGIN_WS_URL`
   and `SLASHVIBE_PLUGIN_TOKEN`. If either is missing, the app did not launch
   you: print why and exit. There is nothing to guess.
2. **`hello` is the first frame on every connection.** Send nothing else before
   `helloAck`. Otherwise: `error` with `invalidMessage`, and the connection
   closes.
3. **`ready` comes once per connection, after initialization, before any
   business message.** Queue what your code produces until then. A business
   message that arrives first closes the connection.
4. **Answer every `ping` with `pong`, from the event loop, within 5 seconds.**
   Never block the loop for more than a few seconds. Otherwise the app sends
   `SIGKILL` and restarts the plugin with a growing delay.
5. **Exit only on `shutdown`, `SIGTERM` or `SIGINT`.** On any other disconnect,
   reconnect with backoff and start again from `hello`. A process that exits
   because the socket closed becomes a crash loop.
6. **Send pixel frames, component trees and `displayStop` only between
   `displayStarted` and `displayStopped`.** Otherwise: `invalidMessage`.
   Inside a session, send something at least every 2 seconds.
7. **Request only what `helloAck.capabilities` lists.** An older app may send
   no capabilities at all.
8. **A text frame is one JSON object with `op` at the top level. A binary frame
   is one op byte and nothing else before the payload.** Leave optional fields
   out instead of sending `null`.
9. **Config comes from the file in `SLASHVIBE_PLUGIN_CONFIG`; secrets live in
   it.** They never appear in the environment or in arguments, and they never
   go into logs, command lines or URLs.
10. **State goes under `SLASHVIBE_PLUGIN_DATA`.** The install directory is
    replaced on upgrade.
11. **Give the process nothing to wait for at exit.** Run cleanup, flush
    stdout and stderr, exit 0. The app sends `SIGTERM` after 2 seconds and
    `SIGKILL` after 5.
12. **If the same rule is broken on every connection, stop reconnecting.** Exit
    after a few `invalidMessage` disconnects in a row; the app restarts the
    plugin and shows the restarts. A client that flaps forever is invisible to
    the user.

Before you call the client done, work through the checklist in
`docs/implementing.md` and report which rows you verified and how. Say which
rows you could not verify; do not skip a row silently.

## Part 3. Changing the SDK

### Order of changes

The wire contract belongs to the app. Change things in this order:

1. The host specification under `docs/modules/Plugins/`.
2. The app's codec and its tests under `Sources/` and `Tests/`.
3. The SDK: both libraries (`node/src`, `swift/`), the schemas, the docs in
   `docs/`, and the rules in the templates' `AGENTS.md`.
4. The tests that keep all of it together: `node/test` and
   `Tests/.../PluginSDKDocsTests`, `PluginSDKConformanceTests`.

A protocol change that stops before step 3 leaves every plugin author with
docs that describe something the app no longer does.

### Rules

- **Both libraries, always.** Same names, same meaning. A behavior added to one
  is added to the other in the same change, or the difference is written into
  the parity table of `docs/swift.md`.
- **One behavior suite, two implementations.** `node/test/library.test.js` runs
  against the Node library and, through `SLASHVIBE_TEST_DRIVER`, against the
  compiled Swift driver. A new behavior needs a driver command in
  `node/test/helpers/driver.js` and in `swift/tests/ConformanceMain.swift`.
  A test that cannot apply to Swift says why when it skips.
- **Rebuild, never hand-edit.** After a change under `node/src`, run
  `npm run build` and commit `node/dist` with it.
- **No runtime dependencies.** Development dependencies are for the tests.
  Node 22.4 is the floor: the library uses the `WebSocket` Node ships with.
- **English, everywhere under `sdk/`.** Code comments included. Comments state
  constraints, invariants, ordering and where a rule comes from. They do not
  narrate the change.
- **Docs are tested, so change the docs through their examples.** An example
  in a tagged code block is decoded by the app's real code
  (`json plugin-link:<op>`, `json plugin-view`, `json plugin-manifest`,
  `json plugin-manifest-invalid`). A doc whose example no longer decodes fails
  a test: that is the signal to fix the doc, not the example.
- **Authority stays in `docs/`.** `sdk/docs` is the English reference for
  authors. When it disagrees with the host specification, the
  specification wins and `sdk/docs` has a bug.
- **Nothing without a plugin that needs it.** A capability, an option or a
  convenience joins the SDK when a real plugin cannot do without it.

### Verify

```sh
cd sdk/node
npm test               # builds the Node library; behavior tests; schemas; every doc example
npm run test:swift     # the same behavior tests against the Swift library

cd ../..
./Scripts/testing/run_single_test.sh SlashVibeLogicTests/PluginSDKConformanceTests
./Scripts/testing/run_single_test.sh SlashVibeLogicTests/PluginSDKDocsTests
./Scripts/testing/run_tests.sh --filter DevicePlugins
```

`PluginSDKConformanceTests` runs both libraries, both templates (and any
plugins placed under `plugins/` or passed via `TEST_RUNNER_SLASHVIBE_PLUGIN_SMOKE`)
against the app's real connection server and process host. It starts real
processes and compiles Swift on the fly: give it a minute.

It also checks a plugin from anywhere on disk, through the same real chain:

```sh
TEST_RUNNER_SLASHVIBE_PLUGIN_SMOKE=/path/to/plugin \
  ./Scripts/testing/run_single_test.sh SlashVibeLogicTests/PluginSDKConformanceTests
```

Read the raw log to see the plugin's id in `pluginLink.session ready plugin=…`
before you trust a pass: without the `TEST_RUNNER_` prefix the variable does
not reach the test, and the run passes without checking the plugin.

When you report, list what each command covered, and what it could not: for
example a check that was skipped because a runtime was not installed.
